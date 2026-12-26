#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

/// Generates a crisp Apple-style dark Liquid Glass trackpad AppIcon.icns with zero external assets.
func renderIcon(size: Int) -> NSImage {
    let s = CGFloat(size)
    let img = NSImage(size: NSSize(width: s, height: s))
    img.lockFocus()
    defer { img.unlockFocus() }

    guard let ctx = NSGraphicsContext.current?.cgContext else { return img }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS squircle inset (~9.5% margin for optical alignment in System Settings & Finder)
    let pad = s * 0.085
    let cardRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = cardRect.width * 0.225
    let bgPath = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Soft outer ambient shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.025), blur: s * 0.055, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.addPath(bgPath)
    ctx.setFillColor(NSColor(red: 0.11, green: 0.11, blue: 0.16, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Deep twilight slate-indigo glass body gradient
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let cs = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(red: 0.21, green: 0.19, blue: 0.30, alpha: 1.0).cgColor,
        NSColor(red: 0.11, green: 0.11, blue: 0.17, alpha: 1.0).cgColor,
        NSColor(red: 0.07, green: 0.07, blue: 0.11, alpha: 1.0).cgColor,
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: s * 0.5, y: cardRect.maxY), end: CGPoint(x: s * 0.5, y: cardRect.minY), options: [])
    }

    // Subtle specular top glow simulating Liquid Glass surface
    let glowCenter = CGPoint(x: s * 0.5, y: cardRect.maxY - cardRect.height * 0.12)
    let glowColors = [
        NSColor(red: 0.78, green: 0.76, blue: 1.0, alpha: 0.26).cgColor,
        NSColor(red: 0.65, green: 0.60, blue: 1.0, alpha: 0.0).cgColor,
    ] as CFArray
    if let glow = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(glow, startCenter: glowCenter, startRadius: 0, endCenter: glowCenter, endRadius: cardRect.width * 0.62, options: [])
    }

    // Inner trackpad glass surface plate
    let padW = cardRect.width * 0.72
    let padH = cardRect.height * 0.52
    let padRect = CGRect(
        x: cardRect.midX - padW * 0.5,
        y: cardRect.midY - padH * 0.5,
        width: padW,
        height: padH
    )
    let padRadius = padH * 0.22
    let padPath = CGPath(roundedRect: padRect, cornerWidth: padRadius, cornerHeight: padRadius, transform: nil)

    ctx.addPath(padPath)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
    ctx.fillPath()

    ctx.addPath(padPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.014))
    ctx.strokePath()

    // Three minimalist luminous fingertip touch points + soft swipe arc (representing 3-finger gesture)
    let dotY = padRect.midY + padH * 0.04
    let spacing = padW * 0.22
    let dotR = padW * 0.075
    let centers = [
        CGPoint(x: padRect.midX - spacing, y: dotY - padH * 0.03),
        CGPoint(x: padRect.midX, y: dotY + padH * 0.05),
        CGPoint(x: padRect.midX + spacing, y: dotY - padH * 0.03),
    ]

    // Subtle motion trail underneath fingertips
    ctx.saveGState()
    ctx.setStrokeColor(NSColor(red: 0.76, green: 0.68, blue: 1.0, alpha: 0.45).cgColor)
    ctx.setLineCap(.round)
    ctx.setLineWidth(max(1.0, s * 0.022))
    ctx.move(to: CGPoint(x: padRect.minX + padW * 0.16, y: padRect.minY + padH * 0.24))
    ctx.addLine(to: CGPoint(x: padRect.maxX - padW * 0.16, y: padRect.minY + padH * 0.24))
    ctx.strokePath()
    ctx.restoreGState()

    for (idx, pt) in centers.enumerated() {
        let alpha: CGFloat = idx == 1 ? 0.96 : 0.78
        // Outer translucent halo
        let haloR = dotR * 1.55
        ctx.setFillColor(NSColor(red: 0.78, green: 0.70, blue: 1.0, alpha: 0.22).cgColor)
        ctx.fillEllipse(in: CGRect(x: pt.x - haloR, y: pt.y - haloR, width: haloR * 2, height: haloR * 2))

        // Crisp glowing fingertip core
        ctx.setFillColor(NSColor.white.withAlphaComponent(alpha).cgColor)
        ctx.fillEllipse(in: CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2))
    }

    ctx.restoreGState()

    // Crisp outer specular hairline bevel
    ctx.addPath(bgPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    return img
}

func savePNG(_ image: NSImage, to url: URL) throws {
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "MakeIcon", code: 1)
    }
    try data.write(to: url)
}

let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "Resources/AppIcon.icns"
let outURL = URL(fileURLWithPath: outPath)
let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("TrackpadMiniIcon_\(UUID().uuidString).iconset", isDirectory: true)
try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmpDir) }

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
    try savePNG(renderIcon(size: px), to: tmpDir.appendingPathComponent(name))
}

try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpDir.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
if proc.terminationStatus != 0 {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Generated \(outURL.path)")
